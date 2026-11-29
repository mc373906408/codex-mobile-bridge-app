#!/usr/bin/env python3
"""Prepare local iOS parity inputs from the exact reviewed Bridge checkout."""
import argparse
import base64
import gzip
import json
import os
import subprocess
from pathlib import Path


def packed(data):
    return base64.b64encode(gzip.compress(data, mtime=0)).decode('ascii')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reference', type=Path,
                        default=Path(os.environ.get('BRIDGE_DESKTOP_ROOT', '../codex-mobile-bridge')))
    parser.add_argument('--output', type=Path,
                        default=Path('.tmp/parity-integration-defines.json'))
    args = parser.parse_args()
    app = Path(__file__).resolve().parents[1]
    expected = json.loads((app / 'toolchains.json').read_text())['gateway_commit']
    actual = subprocess.check_output(
        ['git', '-C', str(args.reference), 'rev-parse', 'HEAD'], text=True).strip()
    if actual != expected:
        raise SystemExit(f'Reference commit must be {expected}; found {actual}')
    fixture = (app / 'test/fixtures/mobile_parity.json').read_bytes()
    if json.loads(fixture)['commit'] != expected:
        raise SystemExit('Synthetic fixture does not match the reference commit')
    web = args.reference / 'web'
    manifest = json.loads((web / 'assets.json').read_text())
    sources = [web / path for bundle in ('/style.css', '/presentation.css')
               for path in manifest[bundle]]
    css = '\n'.join(path.read_text() for path in sources).encode()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps({
        'PARITY_FIXTURE_GZIP_BASE64': packed(fixture),
        'PARITY_REFERENCE_CSS_GZIP_BASE64': packed(css),
    }) + '\n')
    print(f'Prepared fixture and {len(sources)} CSS sources from {actual} in {args.output}')


if __name__ == '__main__':
    main()
