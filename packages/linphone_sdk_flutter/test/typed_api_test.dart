import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:linphone_sdk_flutter/typed.dart';

void main() {
  late Directory temp;
  late File library;
  late ffi.DynamicLibrary native;

  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('linphone-typed-abi-');
    final source = await File('${temp.path}/runtime.c').writeAsString(_fixture);
    library = File('${temp.path}/liblinphone.so.10');
    final result = await Process.run('cc', [
      '-shared',
      '-fPIC',
      '-Wall',
      '-Wextra',
      '-Werror',
      '-o',
      library.path,
      source.path,
    ]);
    if (result.exitCode != 0) {
      fail('Could not build the native test fixture:\n${result.stderr}');
    }
    native = ffi.DynamicLibrary.open(library.path);
  });

  tearDownAll(() async {
    native.close();
    await temp.delete(recursive: true);
  });

  group('typed FFI API (local C fixture; no SIP traffic)', () {
    int readInt(String symbol) =>
        native.lookupFunction<ffi.Int Function(), int Function()>(symbol)();
    void step(String symbol) =>
        native.lookupFunction<ffi.Void Function(), void Function()>(symbol)();

    test(
      'starts one core, retains audio calls, and cleans up owned handles',
      () async {
        final pending = LinphoneCoreSession.open(libraryPath: library.path);
        await expectLater(
          LinphoneCoreSession.open(libraryPath: library.path),
          throwsA(isA<LinphoneSdkException>()),
        );
        final core = await pending;
        try {
          expect(core.state, SipCoreState.on);
          expect(core.calls, isEmpty);
          expect(
            () => core.register(
              const LinphoneAccountConfig(
                identity: 'sips:alice@example.test',
                registrar: 'sip:example.test',
                username: 'external-login',
                password: 'fixture-only',
                transport: SipTransport.udp,
              ),
            ),
            throwsA(isA<LinphoneSdkException>()),
          );

          final account = core.register(
            const LinphoneAccountConfig(
              identity: 'sip:alice@example.test',
              registrar: 'sips:example.test',
              username: 'external-login',
              password: 'fixture-only',
            ),
          );
          expect(readInt('fixture_auth_mapping_ok'), 1);
          expect(account.state, SipRegistrationState.progress);
          core.iterate();
          expect(account.state, SipRegistrationState.ok);
          expect(core.account, same(account));

          final call = core.dial('sip:bob@example.test');
          expect(core.calls.single, same(call));
          expect(call.direction, SipCallDirection.outgoing);
          expect(call.remoteParty?.username, 'bob');
          expect(call.remoteParty?.domain, 'example.test');
          expect(call.duration, const Duration(seconds: 3));
          expect(
            () => account.unregister(),
            throwsA(isA<LinphoneSdkException>()),
          );
          expect(call.state, SipCallState.outgoingInit);
          core.iterate();
          expect(call.state, SipCallState.streamsRunning);
          call.setMicrophoneMuted(true);
          expect(call.isMicrophoneMuted, isTrue);
          call.sendDtmf('d');
          expect(readInt('fixture_dtmf'), 'D'.codeUnitAt(0));
          expect(() => call.sendDtmf('12'), throwsArgumentError);
          call.hold();
          expect(call.state, SipCallState.paused);
          call.resume();
          expect(call.state, SipCallState.streamsRunning);
          call.hangUp();
          expect(call.state, SipCallState.end);
          core.iterate();
          expect(core.calls, isEmpty);
          expect(call.state, SipCallState.released);
          call.dispose();
          expect(call.isDisposed, isTrue);
          expect(() => call.state, throwsA(isA<LinphoneSdkException>()));

          step('fixture_incoming_call');
          final inbound = core.calls.single;
          expect(inbound.direction, SipCallDirection.incoming);
          expect(inbound.state, SipCallState.incomingReceived);
          inbound.answer();
          expect(inbound.state, SipCallState.streamsRunning);
          inbound.hangUp();
          core.iterate();

          account.unregister();
          expect(account.isUnregistering, isTrue);
          core.iterate();
          expect(account.state, SipRegistrationState.cleared);
          expect(account.isClosed, isTrue);
          expect(core.account, isNull);
        } finally {
          await core.close();
        }
        expect(readInt('fixture_live_allocations'), 0);
        expect(core.isClosed, isTrue);
        expect(() => core.calls, throwsA(isA<LinphoneSdkException>()));
        final reopened = await LinphoneCoreSession.open(
          libraryPath: library.path,
        );
        await reopened.close();
        expect(reopened.isClosed, isTrue);
        expect(readInt('fixture_live_allocations'), 0);
      },
    );

    test(
      'rejects a JNI SDK before trying to create a Dart-owned core',
      () async {
        final jni = File('${temp.path}/libjni_fixture.so');
        final result = await Process.run('cc', [
          '-shared',
          '-fPIC',
          '-DTEST_JNI_ENTRYPOINT',
          '-o',
          jni.path,
          '${temp.path}/runtime.c',
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        final jniLibrary = ffi.DynamicLibrary.open(jni.path);
        try {
          await expectLater(
            LinphoneCoreSession.open(libraryPath: jni.path),
            throwsA(
              isA<LinphoneSdkException>().having(
                (error) => error.message,
                'message',
                contains('JVM/JNI'),
              ),
            ),
          );
          final allocations = jniLibrary
              .lookupFunction<ffi.Int Function(), int Function()>(
                'fixture_live_allocations',
              );
          expect(allocations(), 0);
        } finally {
          jniLibrary.close();
        }
      },
    );

    test('failed load does not strand the isolate lease', () async {
      await expectLater(
        LinphoneCoreSession.open(libraryPath: '${temp.path}/missing.so'),
        throwsA(isA<LinphoneSdkException>()),
      );
      final core = await LinphoneCoreSession.open(libraryPath: library.path);
      try {
        final account = core.register(
          const LinphoneAccountConfig(
            identity: 'sip:alice@example.test',
            registrar: 'sip:example.test',
            username: 'alice',
            password: 'fixture-only',
          ),
        );
        expect(readInt('fixture_auth_mapping_ok'), 2);
        expect(account.isClosed, isFalse);
      } finally {
        await core.close();
      }
      expect(readInt('fixture_live_allocations'), 0);
    });

    test(
      'unfinished native shutdown retains lease until a successful retry',
      () async {
        final core = await LinphoneCoreSession.open(libraryPath: library.path);
        await expectLater(
          core.close(timeout: Duration.zero),
          throwsA(isA<LinphoneSdkException>()),
        );
        expect(core.state, SipCoreState.shutdown);
        await expectLater(
          LinphoneCoreSession.open(libraryPath: library.path),
          throwsA(isA<LinphoneSdkException>()),
        );
        await core.close();
        expect(core.isClosed, isTrue);
        expect(readInt('fixture_live_allocations'), 0);
      },
    );
  }, skip: !Platform.isLinux);
}

// A small, deterministic native ABI fixture separate from the generated C
// bindings. These tests exercise the Flutter/Dart-to-C call path and refcounts,
// not production codecs, networking, audio devices or SIP interoperability.
const _fixture = r'''
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef uint8_t bool_t;
typedef struct {
  const char *user;
  int secure, transport;
} Address;
typedef struct {
  int ref, state;
} Account;
typedef struct {
  int ref, state, direction, muted;
  Address remote;
} Call;
typedef struct Node {
  struct Node *next, *prev;
  void *data;
} Node;
typedef struct {
  int state;
  Account *account;
  Call *call;
  Node node;
} Core;
typedef struct {
  bool_t audio, video;
} Params;

static Core *core;
static int allocations, auth_mapping, dtmf;

static void *alloc(size_t size) { ++allocations; return calloc(1, size); }
static void release(void *ptr) { --allocations; free(ptr); }

int fixture_live_allocations(void) { return allocations; }
int fixture_auth_mapping_ok(void) { return auth_mapping; }
int fixture_dtmf(void) { return dtmf; }

const char *linphone_core_get_version(void) { return "5.5.49"; }
#ifdef TEST_JNI_ENTRYPOINT
int JNI_OnLoad(void *vm, void *reserved) { (void)vm; (void)reserved; return 0; }
#endif
void *linphone_factory_get(void) { return &allocations; }
Core *linphone_factory_create_core_3(
    void *factory, const char *config, const char *factory_config, void *context) {
  (void)factory;
  if (config || factory_config || context || core) return NULL;
  core = alloc(sizeof *core);
  core->state = 5;
  return core;
}
#define CORE_TOGGLE(name) void name(Core *c, bool_t value) { (void)c; (void)value; }
CORE_TOGGLE(linphone_core_enable_auto_iterate)
CORE_TOGGLE(linphone_core_enable_push_notification)
CORE_TOGGLE(linphone_core_enable_video_capture)
CORE_TOGGLE(linphone_core_enable_video_display)
CORE_TOGGLE(linphone_core_verify_server_certificates)
CORE_TOGGLE(linphone_core_verify_server_cn)
void linphone_core_set_max_calls(Core *c, int n) { (void)c; (void)n; }
int linphone_core_start(Core *c) { c->state = 2; return 0; }
int linphone_core_get_global_state(Core *c) { return c->state; }
void linphone_core_stop_async(Core *c) { c->state = 3; }

void linphone_account_unref(Account *a) { if (--a->ref == 0) release(a); }
void linphone_call_unref(Call *call) { if (--call->ref == 0) release(call); }
void linphone_core_unref(Core *c) {
  if (c->account) linphone_account_unref(c->account);
  if (c->call) linphone_call_unref(c->call);
  core = NULL;
  release(c);
}
void linphone_core_iterate(Core *c) {
  if (c->state == 3) c->state = 0;
  if (c->account && c->account->state == 1) c->account->state = 2;
  if (c->account && c->account->state == 5) {
    c->account->state = 3;
    linphone_account_unref(c->account);
    c->account = NULL;
  }
  if (c->call && c->call->state == 3) c->call->state = 8;
  if (c->call && c->call->state == 14) {
    c->call->state = 19;
    linphone_call_unref(c->call);
    c->call = NULL;
  }
}
Address *linphone_factory_create_address(void *factory, const char *uri) {
  (void)factory;
  Address *a = alloc(sizeof *a);
  if (strstr(uri, "alice@")) a->user = "alice";
  if (strstr(uri, "bob@")) a->user = "bob";
  a->secure = strncmp(uri, "sips:", 5) == 0;
  return a;
}
void linphone_address_unref(Address *a) { release(a); }
const char *linphone_address_get_username(Address *a) { return a->user; }
const char *linphone_address_get_domain(Address *a) { (void)a; return "example.test"; }
int linphone_address_get_port(Address *a) { (void)a; return 0; }
bool_t linphone_address_get_secure(Address *a) { return a->secure; }
int linphone_address_set_transport(Address *a, unsigned transport) {
  a->transport = transport; return 0;
}
void *linphone_core_create_account_params(Core *c) { (void)c; return alloc(1); }
void linphone_account_params_unref(void *p) { release(p); }
int linphone_account_params_set_identity_address(void *p, Address *a) { (void)p; return a ? 0 : -1; }
int linphone_account_params_set_server_address(void *p, Address *a) { (void)p; return a ? 0 : -1; }
void linphone_account_params_enable_register(void *p, bool_t b) { (void)p; (void)b; }
void linphone_account_params_enable_unregister_at_stop(void *p, bool_t b) { (void)p; (void)b; }
Account *linphone_core_create_account(Core *c, void *p) {
  (void)c; (void)p; Account *a = alloc(sizeof *a); a->ref = 1; return a;
}
int linphone_core_add_account(Core *c, Account *a) {
  c->account = a; ++a->ref; a->state = 1; return 0;
}
void linphone_core_remove_account(Core *c, Account *a) { (void)c; a->state = 5; }
void linphone_core_set_default_account(Core *c, Account *a) { (void)c; (void)a; }
int linphone_account_get_state(Account *a) { return a->state; }
void *linphone_factory_create_auth_info(void *factory, const char *user,
    const char *userid, const char *password, const char *ha1,
    const char *realm, const char *domain) {
  (void)factory; (void)ha1; (void)realm;
  auth_mapping = 0;
  if (!strcmp(user, "alice") && !strcmp(password, "fixture-only") && !strcmp(domain, "example.test")) {
    if (userid && !strcmp(userid, "external-login")) auth_mapping = 1;
    if (!userid) auth_mapping = 2;
  }
  return alloc(1);
}
void linphone_core_add_auth_info(Core *c, void *a) { (void)c; (void)a; }
void linphone_core_remove_auth_info(Core *c, void *a) { (void)c; (void)a; }
void linphone_auth_info_unref(void *a) { release(a); }

static Call *make_call(Core *c, int state, int direction) {
  Call *call = alloc(sizeof *call);
  call->ref = 1;
  call->state = state;
  call->direction = direction;
  call->remote.user = "bob";
  c->call = call;
  return call;
}
void fixture_incoming_call(void) { make_call(core, 1, 1); }
Node *linphone_core_get_calls(Core *c) {
  if (!c->call) return NULL;
  c->node.data = c->call; return &c->node;
}
Node *bctbx_list_next(const Node *node) { return node->next; }
void *bctbx_list_get_data(const Node *node) { return node->data; }
int linphone_core_get_calls_nb(Core *c) { return c->call ? 1 : 0; }
Params *linphone_core_create_call_params(Core *c, Call *call) {
  (void)c; (void)call; return alloc(sizeof(Params));
}
void linphone_call_params_enable_audio(Params *p, bool_t b) { p->audio = b; }
void linphone_call_params_enable_video(Params *p, bool_t b) { p->video = b; }
void linphone_call_params_set_account(Params *p, Account *a) { (void)p; (void)a; }
void linphone_call_params_unref(Params *p) { release(p); }
Call *linphone_core_invite_address_with_params(Core *c, Address *a, Params *p) {
  (void)a;
  return p->audio && !p->video ? make_call(c, 3, 0) : NULL;
}
int linphone_call_accept_with_params(Call *call, Params *p) {
  if (p->audio && !p->video) { call->state = 8; return 0; }
  return -1;
}
Call *linphone_call_ref(Call *call) { ++call->ref; return call; }
int linphone_call_get_state(Call *call) { return call->state; }
int linphone_call_get_dir(Call *call) { return call->direction; }
Address *linphone_call_get_remote_address(Call *call) { return &call->remote; }
int linphone_call_get_duration(Call *call) { (void)call; return 3; }
bool_t linphone_call_get_microphone_muted(Call *call) { return call->muted; }
void linphone_call_set_microphone_muted(Call *call, bool_t v) { call->muted = v; }
int linphone_call_send_dtmf(Call *call, char digit) { (void)call; dtmf = digit; return 0; }
int linphone_call_terminate(Call *call) { call->state = 14; return 0; }
int linphone_call_pause(Call *call) { call->state = 10; return 0; }
int linphone_call_resume(Call *call) { call->state = 8; return 0; }
''';
