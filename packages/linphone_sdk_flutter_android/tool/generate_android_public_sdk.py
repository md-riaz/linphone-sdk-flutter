#!/usr/bin/env python3
"""Generate an exact Java SDK allowlist from the pinned official Android AAR."""
import argparse
import collections
import hashlib
import json
import pathlib
import re
import subprocess
import tempfile
import zipfile

SDK_VERSION = '5.5.49'
AAR_SHA256 = '8e4af381eabe8e330f52dbad795aa0190b328878ecf4861088bd66ff6ecd8ff1'
PACKAGE = 'org.linphone.core.'
DESC = re.compile(r'\[*[ZBCSIJFDV]|\[*L[^;]+;')
# These operations conflict with the bridge's one-Core and pinned SDK lifecycle.
CORE_CONTROL = {
    'start', 'stop', 'stopAsync', 'iterate', 'setAutoIterateEnabled',
    'setUseAppAudioSession', 'setNativeRingingEnabled',
}
FACTORY_CONTROL = {
    'instance', 'clean', 'setRootCaData', 'setTopResourcesDir',
    'setDataResourcesDir', 'setSoundResourcesDir', 'setRingResourcesDir',
    'setImageResourcesDir', 'setMspluginsDir', 'setLiblinphonePluginsDir',
    'setConfigDir', 'setDataDir', 'setDownloadDir', 'setCacheDir',
}
LOW_LEVEL = {
    'getNativePointer', 'getUserData', 'setUserData',
    'ref', 'unref', 'delete', 'destroy', 'finalize',
}
LISTENER_OPS = {'addListener', 'removeListener'}

def nullable_arguments(verbose):
    """Read the pinned class files' invisible and visible parameter annotations."""
    result = {}
    for class_block in re.split(r'^Classfile ', verbose, flags=re.M):
        owner = re.search(r'^public (?:\w+ )*(?:class|interface) org\.linphone\.core\.([\w$]+)',
                          class_block, flags=re.M)
        if not owner:
            continue
        for member in re.split(r'^  (?=public )', class_block, flags=re.M)[1:]:
            if '(' not in member.splitlines()[0]:
                continue
            method_name = member.split('(', 1)[0].rsplit(' ', 1)[-1]
            descriptor = re.search(r'^    descriptor: (\([^\n]+)', member, flags=re.M)
            if not descriptor:
                continue
            parameters = set()
            current = None
            in_param_annotations = False
            for line in member.splitlines():
                if re.match(r'^    \S', line):
                    in_param_annotations = bool(re.match(
                        r'^    Runtime(?:Invisible|Visible)ParameterAnnotations:', line))
                    current = None
                if not in_param_annotations:
                    continue
                parameter = re.match(r'^      parameter (\d+):$', line)
                if parameter:
                    current = int(parameter.group(1))
                elif current is not None and line.strip() == 'androidx.annotation.Nullable':
                    parameters.add(current)
            if parameters:
                key = f'{owner.group(1)}#{method_name}{descriptor.group(1)}'
                result[key] = sorted(parameters)
    return result

def generate(aar, javap):
    digest = hashlib.file_digest(aar.open('rb'), 'sha256').hexdigest()
    if digest != AAR_SHA256:
        raise ValueError(f'Wrong {SDK_VERSION} AAR SHA-256: {digest}')
    with zipfile.ZipFile(aar) as file, tempfile.TemporaryDirectory() as directory:
        source = pathlib.Path(directory) / 'classes.jar'
        source.write_bytes(file.read('classes.jar'))
        with zipfile.ZipFile(source) as jar:
            types = [
                path.removesuffix('.class').replace('/', '.')
                for path in sorted(jar.namelist())
                if path.count('/') == 3 and path.startswith('org/linphone/core/')
                and path.endswith('.class') and not any(
                    token in path for token in ('Impl.class', 'ListenerStub.class')
                ) and not re.search(r'\$\d', path)
            ]
        listing = subprocess.check_output(
            [javap, '-public', '-s', '-classpath', str(source), *types],
            text=True, encoding='utf-8',
        )
        verbose = subprocess.check_output(
            [javap, '-public', '-v', '-classpath', str(source), *types],
            text=True, encoding='utf-8',
        )
    nullable = nullable_arguments(verbose)
    declarations = {}
    enum_names = {}
    for block in re.split(r'^Compiled from .*?\n', listing, flags=re.M):
        match = re.match(
            r'public (?:\w+ )*(?:class|interface) (org\.linphone\.core\.[\w$]+)'
            r'(.*?)\{\n', block, flags=re.S,
        )
        if not match:
            continue
        name = match.group(1).removeprefix(PACKAGE)
        methods = []
        for method in re.finditer(r'^  (public [^\n]*\([^\n]*\)[^\n]*);\n'
                                  r'    descriptor: (\([^\n]+)$', block, flags=re.M):
            header, signature = method.groups()
            method_name = header.split('(', 1)[0].rsplit(' ', 1)[-1]
            methods.append((method_name, signature, 'static' in header.split(' ')))
        is_enum = 'extends java.lang.Enum<' in match.group(2)
        declarations[name] = (is_enum, methods)
        if is_enum:
            enum_names[name] = re.findall(r'^  public static final ' +
                                          re.escape(PACKAGE + name) + r' ([\w$]+);$',
                                          block, flags=re.M)

    owners = {name for name, (enum, _) in declarations.items()
              if not enum and '$' not in name and not name.endswith('Listener')}
    enum_types = {name for name, (enum, _) in declarations.items() if enum}
    listeners = {name for name in declarations if name.endswith('Listener')}

    def supported(descriptor):
        if descriptor.startswith('['):
            return supported(descriptor[1:])
        if descriptor == 'Ljava/lang/String;' or len(descriptor) == 1:
            return True
        simple = descriptor.replace('/', '.').removeprefix('L' + PACKAGE).removesuffix(';')
        return simple in owners or simple in enum_types

    operations = collections.defaultdict(list)
    events = {}
    registrations = {}
    omitted = []
    for owner in sorted(owners):
        opt = declarations[owner][1]
        ld = f'(Lorg/linphone/core/{owner}Listener;)V'
        if {(name, descriptor) for name, descriptor, _ in opt} >= {
            ('addListener', ld), ('removeListener', ld)
        } and owner + 'Listener' in listeners:
            registrations[owner] = owner + 'Listener'
        for method, args, static in opt:
            key = f'{owner}#{method}{args}'
            types = DESC.findall(args)
            reason = None
            if method.startswith(PACKAGE):
                reason = 'constructor; use a managed factory or core helper'
            elif static:
                reason = 'static utility is outside the owned-object API'
            elif method in LOW_LEVEL:
                reason = 'opaque native pointer, app-owned state, or unsafe reference control'
            elif method in LISTENER_OPS:
                reason = 'use subscribe/unsubscribe for owned listener lifecycle'
            elif owner == 'Core' and method in CORE_CONTROL:
                reason = 'bridge owns the Core lifecycle, iteration, and platform integration'
            elif owner == 'Factory' and (
                method in FACTORY_CONTROL or 'Core' in method and method.startswith('create')
            ):
                reason = 'bridge owns Core construction, shared resources, and process ownership'
            elif bad := [descriptor for descriptor in types if not supported(descriptor)]:
                reason = 'type not representable across Flutter channel: ' + ','.join(sorted(set(bad)))
            if reason is None:
                operations[owner].append(key)
            else:
                omitted.append({'operation': key, 'reason': reason})

    for owner, listener in registrations.items():
        available = []
        for method, signature, static in declarations[listener][1]:
            key = f'{listener}#{method}{signature}'
            if static or not signature.endswith(')V') or any(
                not supported(descriptor) for descriptor in DESC.findall(signature)
            ):
                omitted.append({'operation': key, 'reason': 'callback result or arguments not channel-safe'})
            else:
                available.append(key)
        if available:
            events[owner] = sorted(set(available))
    return {
        'sdkVersion': SDK_VERSION,
        'aarSha256': AAR_SHA256,
        'operations': {owner: sorted(set(ops)) for owner, ops in sorted(operations.items()) if ops},
        'callbacks': events,
        'listenerTypes': {owner: registrations[owner] for owner in events},
        'enums': dict(sorted(enum_names.items())),
        'nullableArguments': {key: nullable[key] for key in sorted(
            {key for keys in operations.values() for key in keys} & nullable.keys())},
        'excluded': sorted(omitted, key=lambda row: row['operation']),
    }

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('aar', type=pathlib.Path)
    parser.add_argument('--javap', default='javap')
    parser.add_argument('--output', type=pathlib.Path, default=pathlib.Path(__file__).resolve().parents[1] /
                        'android/src/main/assets/linphone_sdk_flutter_android/public-sdk-catalog.json')
    arguments = parser.parse_args()
    catalog = generate(arguments.aar, arguments.javap)
    arguments.output.parent.mkdir(parents=True, exist_ok=True)
    arguments.output.write_text(json.dumps(catalog, indent=2) + '\n', encoding='utf-8')
    print('Operations:', sum(map(len, catalog['operations'].values())),
          'Callbacks:', sum(map(len, catalog['callbacks'].values())),
          'Excluded explicit signatures:', len(catalog['excluded']))
