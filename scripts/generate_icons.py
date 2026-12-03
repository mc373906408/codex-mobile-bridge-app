"""Export the pinned desktop artwork to app icons; requires Pillow, no builds."""

import argparse
import hashlib
import io
import json
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
BRAND = ROOT / "assets/branding"


def outputs():
    source = json.loads((BRAND / "source.json").read_text())
    for name, record in source["files"].items():
        if hashlib.sha256((BRAND / name).read_bytes()).hexdigest() != record["sha256"]:
            raise ValueError(f"Pinned artwork changed: {name}")

    result = {}
    images = []
    folder = "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    for theme in ("light", "dark"):
        master = BRAND / f"mobile-{theme}.png"
        image = Image.open(master)
        if image.size != (1024, 1024) or image.convert("RGBA").getextrema()[3] != (255, 255):
            raise ValueError(f"iOS artwork must be opaque 1024x1024: {theme}")
        name = f"icon-1024{'-dark' if theme == 'dark' else ''}.png"
        result[f"{folder}/{name}"] = master.read_bytes()
        entry = {"idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": name}
        if theme == "dark":
            entry["appearances"] = [{"appearance": "luminosity", "value": "dark"}]
        images.append(entry)
        night = "-night" if theme == "dark" else ""
        for density, size in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
            data = io.BytesIO()
            image.convert("RGB").resize((size, size), Image.Resampling.LANCZOS).save(data, format="PNG")
            result[f"android/app/src/main/res/mipmap{night}-{density}/ic_launcher.png"] = data.getvalue()
        result[f"android/app/src/main/res/drawable{night}-nodpi/ic_launcher_art.png"] = (BRAND / f"adaptive-{theme}.png").read_bytes()
        background = "#17181C" if theme == "dark" else "#EDF2F8"
        result[f"android/app/src/main/res/values{night}/brand.xml"] = (
            '<?xml version="1.0" encoding="utf-8"?>\n'
            f'<resources><color name="launcher_background">{background}</color></resources>\n'
        ).encode()
    result[f"{folder}/Contents.json"] = (json.dumps({"images": images, "info": {"version": 1, "author": "xcode"}}, indent=2) + "\n").encode()
    result["android/app/src/main/res/drawable/ic_launcher_foreground.xml"] = (
        '<bitmap xmlns:android="http://schemas.android.com/apk/res/android" '
        'android:src="@drawable/ic_launcher_art" android:gravity="fill"/>\n'
    ).encode()
    result["android/app/src/main/res/drawable/ic_notification.xml"] = (BRAND / "notification.xml").read_bytes()
    result["windows/runner/resources/app_icon.ico"] = (BRAND / "desktop.ico").read_bytes()
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verify generated resources without writing")
    args = parser.parse_args()
    resources = outputs()
    for name, data in resources.items():
        target = ROOT / name
        if args.check:
            if not target.is_file() or target.read_bytes() != data:
                raise ValueError(f"Icon resource needs regeneration: {name}")
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
    print(f"{'Verified' if args.check else 'Generated'} {len(resources)} icon resources from desktop {json.loads((BRAND / 'source.json').read_text())['tag']}.")


if __name__ == "__main__":
    main()
