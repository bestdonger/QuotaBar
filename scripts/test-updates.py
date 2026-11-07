#!/usr/bin/env python3
"""Real Sparkle UI/install tests; isolated apps, local feed and ephemeral signing key."""
import functools
import http.server
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid
import xml.etree.ElementTree as ET

REPO = Path(__file__).resolve().parents[1]
TOOLS = REPO / '.build/artifacts/sparkle/Sparkle/bin'
FRAMEWORK = REPO / '.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework'
SCENARIOS = sys.argv[1:] or ['success', 'no-update', 'bad-archive', 'bad-feed', 'missing-download']
assert set(SCENARIOS) <= {'success', 'no-update', 'bad-archive', 'bad-feed', 'missing-download'}
ROOT = Path(tempfile.mkdtemp(prefix='quotabar-update-tests-'))
WEB = ROOT / 'web'
WEB.mkdir()
REQUESTS = []
IDENTIFIERS = []


def run(*args, **kwargs):
    return subprocess.run([str(x) for x in args], check=True, text=True, **kwargs)


class Handler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        REQUESTS.append((time.time(), self.path))
        super().do_GET()

    def log_message(self, *_):
        pass


server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), functools.partial(Handler, directory=str(WEB)))
threading.Thread(target=server.serve_forever, daemon=True).start()
BASE = f'http://127.0.0.1:{server.server_port}'


def sign(file):
    return run(TOOLS / 'sign_update', '--ed-key-file', ROOT / 'private-key', '-p', file,
               capture_output=True).stdout.strip()


def bundle(path, identifier, directory, scenario, version, public_key):
    contents = path / 'Contents'
    (contents / 'MacOS').mkdir(parents=True)
    (contents / 'Frameworks').mkdir()
    shutil.copy2(ROOT / 'UpdateHarness', contents / 'MacOS/UpdateHarness')
    run('ditto', FRAMEWORK, contents / 'Frameworks/Sparkle.framework', capture_output=True)
    info = {
        'CFBundleExecutable': 'UpdateHarness', 'CFBundleName': 'QuotaBar Update Test',
        'CFBundleIdentifier': identifier, 'CFBundlePackageType': 'APPL',
        'CFBundleShortVersionString': f'0.0.{version}', 'CFBundleVersion': str(version),
        'LSUIElement': True, 'LSMinimumSystemVersion': '14.0',
        'QBTestDirectory': str(directory), 'QBTestScenario': scenario,
        'SUFeedURL': f'{BASE}/{scenario}/appcast.xml', 'SUPublicEDKey': public_key,
        'SUAllowsAutomaticUpdates': False, 'SUAutomaticallyUpdate': False,
        'SUEnableSystemProfiling': False, 'SUVerifyUpdateBeforeExtraction': True,
        'SURequireSignedFeed': True, 'SUScheduledCheckInterval': 86400,
        'NSAppTransportSecurity': {'NSAllowsLocalNetworking': True},
        'CFBundleDevelopmentRegion': 'en',
    }
    with (contents / 'Info.plist').open('wb') as file:
        plistlib.dump(info, file)
    run('codesign', '--force', '--sign', '-', '--identifier', identifier, path, capture_output=True)
    run('codesign', '--verify', '--deep', '--strict', path, capture_output=True)


def exercise(scenario, public_key):
    directory = ROOT / scenario
    directory.mkdir()
    public = WEB / scenario
    public.mkdir()
    identifier = 'local.quotabar.update-test.' + uuid.uuid4().hex
    IDENTIFIERS.append(identifier)
    installed = directory / 'QuotaBarUpdateTest.app'
    bundle(installed, identifier, directory, scenario, 100, public_key)
    candidate = directory / 'candidate/QuotaBarUpdateTest.app'
    bundle(candidate, identifier, directory, scenario, 101, public_key)
    archive = public / 'update.zip'
    run('ditto', '-c', '-k', '--sequesterRsrc', '--keepParent', candidate, archive)
    signature = sign(archive)
    version = '100' if scenario == 'no-update' else '101'
    download = 'missing.zip' if scenario == 'missing-download' else archive.name
    ET.register_namespace('sparkle', 'http://www.andymatuschak.org/xml-namespaces/sparkle')
    sparkle = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
    rss = ET.Element('rss', {'version': '2.0'})
    channel = ET.SubElement(rss, 'channel')
    ET.SubElement(channel, 'title').text = 'Isolated QuotaBar update test'
    item = ET.SubElement(channel, 'item')
    ET.SubElement(item, 'title').text = 'Synthetic update; no account data'
    ET.SubElement(item, sparkle + 'version').text = version
    ET.SubElement(item, sparkle + 'shortVersionString').text = '0.0.' + version
    ET.SubElement(item, 'description').text = 'Synthetic release notes. Test preferences should survive this update.'
    ET.SubElement(item, 'enclosure', {
        'url': f'{BASE}/{scenario}/{download}', 'length': str(archive.stat().st_size),
        'type': 'application/octet-stream', sparkle + 'edSignature': signature,
    })
    feed = public / 'appcast.xml'
    ET.ElementTree(rss).write(feed, encoding='utf-8', xml_declaration=True)
    sign(feed)
    if scenario == 'bad-feed':
        # Still valid XML, but the signed bytes are changed.
        feed.write_bytes(feed.read_bytes().replace(b'Synthetic update;', b'Tampered! update;'))
    if scenario == 'bad-archive':
        data = bytearray(archive.read_bytes())
        data[-1] ^= 1
        archive.write_bytes(data)
    # Candidate must not be available to Launch Services as an alternative app.
    shutil.rmtree(candidate.parent)
    run('open', '-n', installed, '--args', '-AppleLanguages', '(en)')
    events_file = directory / 'events.ndjson'
    events = []
    for _ in range(400):
        time.sleep(0.2)
        if events_file.exists():
            events = [json.loads(line) for line in events_file.read_text().splitlines()]
        if any(x['event'] in ('relaunched', 'finished', 'timeout', 'start-error') for x in events):
            break
    else:
        raise AssertionError(f'{scenario}: harness did not complete; {events}')
    assert not any(x['event'] in ('timeout', 'start-error') for x in events), events
    assert any(x['event'] == 'click' and x['button'] == 'Don’t Check' for x in events), events
    checks = [x['time'] for x in events if x['event'] == 'manual-check']
    assert checks and all(t >= checks[0] for t, p in REQUESTS if p.startswith(f'/{scenario}/'))
    consent = [x['time'] for x in events if x['event'] == 'click' and x['button'] == 'Install Update']
    downloads = [t for t, p in REQUESTS if p.startswith(f'/{scenario}/') and p.endswith('.zip')]
    assert not downloads or (consent and min(downloads) >= consent[0]), 'Downloaded before confirmation'
    with (installed / 'Contents/Info.plist').open('rb') as file:
        current = plistlib.load(file)['CFBundleVersion']
    if scenario == 'success':
        assert current == '101', events
        assert any(x['event'] == 'relaunched' and x['preferencesPreserved'] for x in events), events
        assert any(x['event'] == 'click' and x['button'] == 'Install and Relaunch' for x in events), events
    else:
        assert current == '100', 'Failure replaced the old app'
        result = next(x for x in events if x['event'] == 'finished')
        assert result['domain'] == 'SUSparkleErrorDomain', result
        if scenario == 'no-update':
            assert result['code'] == 1001 and not downloads, result
        elif scenario == 'missing-download':
            assert result['code'] == 2001 and downloads, result
        elif scenario == 'bad-archive':
            assert 3002 in result['errorCodes'] and downloads, result
        elif scenario == 'bad-feed':
            assert set(result['errorCodes']) & {1000, 1002, 3001, 3002} and not downloads, result
    print(f'PASS Sparkle {scenario}: native consent, expected result, app/preferences preserved', flush=True)


try:
    run('swift', 'package', 'resolve', cwd=REPO)
    # Ephemeral test seed, not the publisher's Keychain key. Never served over HTTP.
    code = '''import Foundation
import CryptoKit
let key = Curve25519.Signing.PrivateKey()
let path = CommandLine.arguments[1]
try key.rawRepresentation.base64EncodedString().write(toFile: path, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
print(key.publicKey.rawRepresentation.base64EncodedString())
'''
    key_source = ROOT / 'key.swift'
    key_source.write_text(code)
    public_key = run('swift', key_source, ROOT / 'private-key', capture_output=True).stdout.strip()
    run('swiftc', '-parse-as-library', '-swift-version', '5',
        '-F', FRAMEWORK.parent, '-framework', 'Sparkle',
        '-Xlinker', '-rpath', '-Xlinker', '@executable_path/../Frameworks',
        REPO / 'Tests/UpdateIntegration/UpdateHarness.swift', '-o', ROOT / 'UpdateHarness')
    for scenario in SCENARIOS:
        exercise(scenario, public_key)
    print(f'Artifacts: {ROOT}')
finally:
    server.shutdown()
    (ROOT / 'private-key').unlink(missing_ok=True)
    # Only terminate this run's synthetic harnesses, never QuotaBar or other apps.
    subprocess.run(['pkill', '-f', str(ROOT) + '/.*/Contents/MacOS/UpdateHarness'], capture_output=True)
    time.sleep(0.3)
    for identifier in IDENTIFIERS:
        subprocess.run(['defaults', 'delete', identifier], capture_output=True)
        shutil.rmtree(Path.home() / 'Library/Caches' / identifier, ignore_errors=True)
    # Retain screenshots/events, but not duplicate indexed app bundles or downloaded executables.
    for scenario in SCENARIOS:
        shutil.rmtree(ROOT / scenario / 'QuotaBarUpdateTest.app', ignore_errors=True)
        shutil.rmtree(ROOT / scenario / 'candidate', ignore_errors=True)
    shutil.rmtree(WEB, ignore_errors=True)
    print(f'Test logs/screenshots: {ROOT}', flush=True)
