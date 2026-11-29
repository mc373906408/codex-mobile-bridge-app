#!/usr/bin/env python3
"""Extract locally installed PingFang faces for synthetic captures; never vendor fonts.

Run with a Python interpreter containing fonttools. These diagnostic captures use
PingFang for Latin and Chinese; they do not represent iOS system font fallback.
"""
import argparse
import hashlib
import json
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, help='Installed PingFang.ttc')
    parser.add_argument('--output', type=Path, default=Path('.tmp/parity-fonts'))
    args = parser.parse_args()
    from fontTools.ttLib import TTCollection

    candidates = ([args.source] if args.source else [
        Path('/System/Library/Fonts/PingFang.ttc'),
        *sorted(Path('/System/Library/AssetsV2').glob('**/AssetData/PingFang.ttc')),
    ])
    source = next((path for path in candidates if path.is_file()), None)
    if source is None:
        raise SystemExit('No installed PingFang collection. Use the default capture fonts or --source.')
    collection = TTCollection(source)
    faces = {}
    for font in collection.fonts:
        names = {record.toUnicode() for record in font['name'].names if record.nameID in (1, 2, 16, 17)}
        if 'PingFang SC' not in names:
            continue
        for label, weight in [('Regular', 400), ('Medium', 500), ('Semibold', 600)]:
            if label in names:
                faces[weight] = font
    if set(faces) != {400, 500, 600}:
        raise SystemExit('Installed collection does not provide the three expected PingFang SC faces.')
    args.output.mkdir(parents=True, exist_ok=True)
    outputs = []
    for weight, font in sorted(faces.items()):
        path = args.output / f'PingFangSC-{weight}.ttf'
        font.save(path)
        outputs.append({'file': path.name, 'weight': weight, 'sha256': hashlib.sha256(path.read_bytes()).hexdigest()})
    manifest = {'source': str(source), 'sha256': hashlib.sha256(source.read_bytes()).hexdigest(),
                'family': 'PingFang SC', 'purpose': 'Synthetic layout diagnostics, not native iOS font acceptance', 'outputs': outputs}
    (args.output / 'manifest.json').write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + '\n')
    print(f'Prepared {len(outputs)} local font faces in {args.output}')


if __name__ == '__main__':
    main()
