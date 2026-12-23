"""Protect the approved winter paper-and-fountain-pen brand artwork."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from PIL import Image
from generate_icons import load_master

ROOT = Path(__file__).resolve().parent.parent


class LauncherIconsTest(unittest.TestCase):
    def test_all_platform_resources_match_approved_winter_artwork(self):
        expected = json.loads((ROOT/'tool/approved_icon_sha256.json').read_text())
        for name, digest in expected.items():
            self.assertEqual(hashlib.sha256((ROOT/name).read_bytes()).hexdigest(), digest, name)

    def test_generator_is_reproducible(self):
        expected = json.loads((ROOT/'tool/approved_icon_sha256.json').read_text())
        subprocess.run([sys.executable, str(ROOT/'tool/generate_icons.py')], check=True)
        for name, digest in expected.items():
            self.assertEqual(hashlib.sha256((ROOT/name).read_bytes()).hexdigest(), digest, name)

    def test_in_app_brand_matches_launcher(self):
        self.assertEqual((ROOT/'assets/branding/app-icon.png').read_bytes(),
                         (ROOT/'web/icons/Icon-192.png').read_bytes())

    def test_platform_dimensions_and_transparency(self):
        resources = {'assets/branding/app-icon.png': 192, 'web/favicon.png': 64}
        for size in (192, 512):
            resources[f'web/icons/Icon-{size}.png'] = size
        for density, size in {'mdpi':48, 'hdpi':72, 'xhdpi':96, 'xxhdpi':144, 'xxxhdpi':192}.items():
            resources[f'android/app/src/main/res/mipmap-{density}/ic_launcher.png'] = size
        for name, size in resources.items():
            with Image.open(ROOT/name) as image:
                self.assertEqual(image.size, (size,size), name)
                self.assertEqual(image.mode, 'RGBA', name)
                self.assertEqual(image.getchannel('A').getextrema(), (0,255), name)
                self.assertEqual(image.getpixel((0,0))[3], 0, name)
        for size in (192,512):
            with Image.open(ROOT/f'web/icons/Icon-maskable-{size}.png') as image:
                self.assertEqual(image.size, (size,size))
                self.assertEqual(image.mode, 'RGB')
        ios = ROOT/'ios/Runner/Assets.xcassets/AppIcon.appiconset'
        for item in json.loads((ios/'Contents.json').read_text())['images']:
            size = round(float(item['size'].split('x')[0])*float(item['scale'][:-1]))
            with Image.open(ios/item['filename']) as image:
                self.assertEqual(image.size, (size,size))
                self.assertEqual(image.mode, 'RGB')
        with Image.open(ROOT/'windows/runner/resources/app_icon.ico') as ico:
            self.assertEqual(ico.ico.sizes(), {(s,s) for s in (16,20,24,28,32,36,40,48,64,128,256)})
            for size in ico.ico.sizes():
                image = ico.ico.getimage(size).convert('RGBA')
                self.assertEqual(image.getchannel('A').getextrema(), (0,255), size)
                self.assertEqual(image.getpixel((0,0))[3], 0, size)
                _, top, _, bottom = image.getchannel('A').point(lambda x: 255 if x >= 128 else 0).getbbox()
                self.assertGreaterEqual(bottom - top, round(size[1] * .92) - 1, size)

    def test_master_is_transparent_rgba_1024(self):
        with Image.open(ROOT/'assets/branding/app-icon-master.png') as image:
            self.assertEqual(image.size, (1024,1024))
            self.assertEqual(image.mode, 'RGBA')
            self.assertEqual(image.getchannel('A').getextrema(), (0,255))

    def test_master_rejects_wrong_size_or_missing_artwork(self):
        temporary_root = ROOT/'build/tool-temp/brand-icon-design'
        temporary_root.mkdir(parents=True, exist_ok=True)
        with TemporaryDirectory(dir=temporary_root) as directory:
            path = Path(directory)/'invalid-master.png'
            Image.new('RGB', (512,512)).save(path)
            with self.assertRaisesRegex(ValueError, '1024x1024'):
                load_master(path)
            Image.new('RGBA', (1024,1024), (37,56,73,254)).save(path)
            with self.assertRaisesRegex(ValueError, 'transparent space and opaque artwork'):
                load_master(path)
            Image.new('RGBA', (1024,1024)).save(path)
            with self.assertRaisesRegex(ValueError, 'transparent space and opaque artwork'):
                load_master(path)


if __name__ == '__main__':
    unittest.main()
